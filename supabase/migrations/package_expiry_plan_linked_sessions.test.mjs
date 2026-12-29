import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

const applied = readFileSync(new URL("./20261228233000_package_calendar_expiry.sql", import.meta.url), "utf8");
const sql = readFileSync(new URL("./20261229201000_package_expiry_plan_linked_sessions.sql", import.meta.url), "utf8");
const consumed = readFileSync(
  new URL("./20261223120000_reconcile_billing_periods_and_retry_binding.sql", import.meta.url),
  "utf8",
);
const body = sql.replace(/^--.*$/gm, "");
const consumedFn = consumed.slice(consumed.indexOf("create or replace function public.sessions_consumed"));

test("the applied calendar-expiry migration is left unchanged", () => {
  assert.match(applied, /coalesce\(b\.plan_id, ''\) = ''/);
  assert.match(applied, /package_expiry_sessions_left/);
});

test("expiry remaining sessions call public.sessions_consumed and do not charge unlinked bookings", () => {
  const fn = body.slice(body.indexOf("create or replace function public.package_expiry_sessions_left"));
  const next = fn.slice(0, fn.indexOf("create or replace function public.expire_due_packages"));
  assert.match(next, /public\.sessions_consumed\(p_client, p_plan\)/);
  assert.doesNotMatch(next, /coalesce\(b\.plan_id, ''\) = ''/);
  assert.doesNotMatch(next, /allowedTypes/);
  assert.doesNotMatch(next, /from public\.bookings/);
});

test("sessions_consumed counts only bookings linked to that plan", () => {
  assert.match(consumedFn, /b\.plan_id = p_plan/);
  assert.match(consumedFn, /attendance_status in \('checked-in', 'no-show'\)/);
  assert.match(consumedFn, /is_physical_assessment/);
  assert.doesNotMatch(
    consumedFn.slice(0, consumedFn.indexOf("revoke all on function public.sessions_consumed")),
    /plan_id is null|coalesce\(b\.plan_id, ''\) = ''/,
  );
});

test("the expiry job saves the original allowance before it zeros the override", () => {
  assert.match(sql, /maxSessionsOverrideBeforeExpiry/);
  const expire = body.slice(body.indexOf("create or replace function public.expire_due_packages"));
  const beforeZero = expire.indexOf("maxSessionsOverrideBeforeExpiry");
  const zero = expire.indexOf("'maxSessionsOverride', 0");
  assert.ok(beforeZero >= 0 && zero > beforeZero);
  assert.match(expire, /sessionsRemainingAtExpiry/);
});

test("replaced functions stay service-role only and do not expose contact fields", () => {
  assert.match(body, /revoke all on function public\.package_expiry_sessions_left\(uuid, text, jsonb\) from public, anon, authenticated/i);
  assert.match(body, /revoke all on function public\.expire_due_packages\(\) from public, anon, authenticated/i);
  assert.doesNotMatch(body, /profiles\.email|profiles\.phone/);
});

/// Same remaining rule the Dart helpers and public.sessions_consumed share
/// for a package: linked check-in or no-show only.
function dbSessionsConsumed(clientId, planId, bookings) {
  return bookings.filter((b) =>
    b.clientId === clientId &&
    !b.cancelled &&
    !b.assessment &&
    (b.attendance === "checked-in" || b.attendance === "no-show") &&
    b.planId === planId &&
    !String(b.planId || "").startsWith("single:")
  ).length;
}

function dbSessionsLeft(allowance, clientId, planId, bookings) {
  return Math.max(allowance - dbSessionsConsumed(clientId, planId, bookings), 0);
}

test("unlinked visits, assessments, custom counts, cancels, and duplicate purchases match the app", () => {
  const unlinkedNoShow = { clientId: "c3", planId: null, attendance: "no-show", cancelled: false, assessment: false };
  const linkedUse = { clientId: "c3", planId: "pack", attendance: "checked-in", cancelled: false, assessment: false };
  assert.equal(dbSessionsLeft(8, "c3", "pack", [unlinkedNoShow]), 8);
  assert.equal(dbSessionsLeft(8, "c3", "pack", [unlinkedNoShow, linkedUse]), 7);

  const fiftyOrphan = { clientId: "fifty", planId: null, attendance: "checked-in", cancelled: false, assessment: false };
  assert.equal(dbSessionsLeft(50, "fifty", "fifty", [fiftyOrphan]), 50);

  const assessment = { clientId: "c3", planId: null, attendance: "checked-in", cancelled: false, assessment: true };
  assert.equal(dbSessionsLeft(8, "c3", "pack", [assessment]), 8);

  const customUsed = Array.from({ length: 5 }, (_, i) => ({
    clientId: "coby",
    planId: "pack",
    attendance: "checked-in",
    cancelled: false,
    assessment: false,
    id: i,
  }));
  assert.equal(dbSessionsLeft(6, "coby", "pack", [...customUsed, unlinkedNoShow]), 1);

  const early = { clientId: "c3", planId: "pack", attendance: "early-cancel", cancelled: false, assessment: false };
  const late = { clientId: "c3", planId: "pack", attendance: "late-cancel", cancelled: false, assessment: false };
  const noShow = { clientId: "c3", planId: "pack", attendance: "no-show", cancelled: false, assessment: false };
  assert.equal(dbSessionsLeft(8, "c3", "pack", [early, late, noShow, linkedUse]), 6);

  const firstPurchase = { clientId: "dup", planId: "pack", attendance: "checked-in", cancelled: false, assessment: false };
  const orphan = { clientId: "dup", planId: null, attendance: "no-show", cancelled: false, assessment: false };
  assert.equal(dbSessionsConsumed("dup", "pack", [firstPurchase, orphan]), 1);
  assert.equal(dbSessionsLeft(16, "dup", "pack", [firstPurchase, orphan]), 15);
});

function psql(sqlText) {
  const result = spawnSync("sudo", ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "postgres", "-At", "-c", sqlText], {
    encoding: "utf8",
  });
  if (result.status !== 0) {
    throw new Error(result.stderr || result.stdout || "psql failed");
  }
  return (result.stdout || "").trim();
}

function postgresAvailable() {
  const result = spawnSync("sudo", ["-u", "postgres", "psql", "-d", "postgres", "-c", "select 1"], { encoding: "utf8" });
  return result.status === 0;
}

test("local Postgres: expiry remaining matches sessions_consumed and ignores unlinked visits", { skip: !postgresAvailable() }, () => {
  const consumedStart = consumed.indexOf("create or replace function public.sessions_consumed");
  const consumedEnd = consumed.indexOf("grant execute on function public.sessions_consumed(uuid, text) to service_role;")
    + "grant execute on function public.sessions_consumed(uuid, text) to service_role;".length;
  const consumedSql = consumed.slice(consumedStart, consumedEnd);
  const migrationSql = sql.replace(/notify pgrst, 'reload schema';/g, "");

  psql("drop database if exists plan_linked_sessions;");
  psql("create database plan_linked_sessions;");

  const setup = `
    do $$ begin
      create role anon;
    exception when duplicate_object then null;
    end $$;
    do $$ begin
      create role authenticated;
    exception when duplicate_object then null;
    end $$;
    do $$ begin
      create role service_role;
    exception when duplicate_object then null;
    end $$;
    create table public.profiles (id uuid primary key, name text);
    create table public.clients (profile_id uuid primary key references public.profiles(id), plans jsonb);
    create table public.membership_plans (id text primary key, data jsonb);
    create table public.bookings (
      id uuid primary key default gen_random_uuid(),
      client_id uuid not null,
      date date not null,
      session_type text,
      plan_id text,
      attendance_status text,
      cancelled_at timestamptz,
      is_physical_assessment boolean default false
    );
    create function public.membership_date_in_window(p_date date, p_start date, p_end date, p_open boolean)
    returns boolean language sql immutable as $$ select true $$;
    create function public.client_plan_hold(p_client uuid, p_plan text)
    returns table(held_from date, held_until date, frozen_from date)
    language sql stable as $$ select null::date, null::date, null::date $$;
    create table public.package_expiry_outbox (
      client_id uuid not null,
      plan_id text not null,
      enrollment_start date not null,
      plan_name text not null,
      client_name text not null,
      expired_on date not null,
      sessions_remaining integer not null,
      client_email_sent_at timestamptz,
      owner_email_sent_at timestamptz,
      created_at timestamptz not null default now(),
      primary key (client_id, plan_id, enrollment_start)
    );
    ${consumedSql}
    ${migrationSql}
  `;
  const setupRun = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "plan_linked_sessions"],
    { encoding: "utf8", input: setup },
  );
  if (setupRun.status !== 0) {
    throw new Error(setupRun.stderr || setupRun.stdout || "setup failed");
  }

  const fixtures = `
    insert into public.profiles (id, name) values
      ('c3d526a2-0000-0000-0000-000000000001', 'Example A'),
      ('50ef9c58-0000-0000-0000-000000000002', 'Example B'),
      ('c0b10000-0000-0000-0000-000000000003', 'Coby'),
      ('d0d00000-0000-0000-0000-000000000004', 'Dup');
    insert into public.membership_plans (id, data) values
      ('pack', '{"kind":"package","maxSessions":8,"allowedTypes":["semi-private"],"name":"8 pack"}'),
      ('fifty', '{"kind":"package","maxSessions":50,"allowedTypes":["semi-private"],"name":"50 pack"}');
    insert into public.clients (profile_id, plans) values
      ('c3d526a2-0000-0000-0000-000000000001', '[{"planId":"pack","status":"active","startDate":"2026-12-01","endsAt":"2026-12-19"}]'),
      ('50ef9c58-0000-0000-0000-000000000002', '[{"planId":"fifty","status":"active","startDate":"2026-12-01"}]'),
      ('c0b10000-0000-0000-0000-000000000003', '[{"planId":"pack","status":"active","startDate":"2026-12-01","maxSessionsOverride":6}]'),
      ('d0d00000-0000-0000-0000-000000000004', '[{"planId":"pack","status":"active","startDate":"2026-12-10","entryId":"dec10","maxSessionsOverride":8},{"planId":"pack","status":"active","startDate":"2026-12-16","entryId":"dec16","maxSessionsOverride":8}]');
    insert into public.bookings (client_id, date, session_type, plan_id, attendance_status, is_physical_assessment) values
      ('c3d526a2-0000-0000-0000-000000000001', '2026-11-04', 'semi-private', null, 'no-show', false),
      ('50ef9c58-0000-0000-0000-000000000002', '2026-12-10', 'semi-private', null, 'checked-in', false),
      ('c0b10000-0000-0000-0000-000000000003', '2026-12-02', 'semi-private', 'pack', 'checked-in', false),
      ('c0b10000-0000-0000-0000-000000000003', '2026-12-03', 'semi-private', 'pack', 'checked-in', false),
      ('c0b10000-0000-0000-0000-000000000003', '2026-12-04', 'semi-private', 'pack', 'checked-in', false),
      ('c0b10000-0000-0000-0000-000000000003', '2026-12-05', 'semi-private', 'pack', 'checked-in', false),
      ('c0b10000-0000-0000-0000-000000000003', '2026-12-06', 'semi-private', 'pack', 'no-show', false),
      ('c0b10000-0000-0000-0000-000000000003', '2026-11-04', 'semi-private', null, 'no-show', false),
      ('c0b10000-0000-0000-0000-000000000003', '2026-12-07', 'semi-private', 'pack', 'early-cancel', false),
      ('c0b10000-0000-0000-0000-000000000003', '2026-12-08', 'semi-private', 'pack', 'late-cancel', false),
      ('c3d526a2-0000-0000-0000-000000000001', '2026-12-09', 'semi-private', null, 'checked-in', true),
      ('d0d00000-0000-0000-0000-000000000004', '2026-12-10', 'semi-private', 'pack', 'checked-in', false),
      ('d0d00000-0000-0000-0000-000000000004', '2026-11-04', 'semi-private', null, 'no-show', false);
  `;
  const fixtureRun = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "plan_linked_sessions"],
    { encoding: "utf8", input: fixtures },
  );
  if (fixtureRun.status !== 0) {
    throw new Error(fixtureRun.stderr || fixtureRun.stdout || "fixtures failed");
  }

  const q = (statement) => {
    const result = spawnSync(
      "sudo",
      ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "plan_linked_sessions", "-At", "-c", statement],
      { encoding: "utf8" },
    );
    if (result.status !== 0) throw new Error(result.stderr || result.stdout);
    return (result.stdout || "").trim();
  };

  assert.equal(q("select public.sessions_consumed('c3d526a2-0000-0000-0000-000000000001', 'pack')"), "0");
  assert.equal(
    q("select public.package_expiry_sessions_left('c3d526a2-0000-0000-0000-000000000001', 'pack', '{\"planId\":\"pack\"}'::jsonb)"),
    "8",
  );
  assert.equal(q("select public.sessions_consumed('50ef9c58-0000-0000-0000-000000000002', 'fifty')"), "0");
  assert.equal(
    q("select public.package_expiry_sessions_left('50ef9c58-0000-0000-0000-000000000002', 'fifty', '{\"planId\":\"fifty\"}'::jsonb)"),
    "50",
  );
  assert.equal(q("select public.sessions_consumed('c0b10000-0000-0000-0000-000000000003', 'pack')"), "5");
  assert.equal(
    q("select public.package_expiry_sessions_left('c0b10000-0000-0000-0000-000000000003', 'pack', '{\"maxSessionsOverride\":6}'::jsonb)"),
    "1",
  );
  assert.equal(q("select public.sessions_consumed('d0d00000-0000-0000-0000-000000000004', 'pack')"), "1");
  assert.equal(
    q("select public.package_expiry_sessions_left('d0d00000-0000-0000-0000-000000000004', 'pack', '{\"maxSessionsOverride\":8}'::jsonb)"),
    "7",
  );

  assert.equal(q("select public.expire_due_packages()"), "1");
  const expired = q("select plans->0->>'sessionsRemainingAtExpiry' || ',' || (plans->0->>'maxSessionsOverride') || ',' || (plans->0->>'maxSessionsOverrideBeforeExpiry') || ',' || (plans->0->>'status') from public.clients where profile_id = 'c3d526a2-0000-0000-0000-000000000001'");
  assert.equal(expired, "8,0,8,expired");
});
