import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

const sql = readFileSync(new URL("./20261230194500_primary_follows_sessions.sql", import.meta.url), "utf8");
const body = sql.replace(/^--.*$/gm, "");

test("the migration revokes default grants and does not read contact fields or the old coach column", () => {
  assert.match(body, /revoke all on function public\.sync_primary_membership\(uuid\) from public, anon, authenticated/i);
  assert.match(body, /revoke all on function public\.sync_primary_memberships\(\) from public, anon, authenticated/i);
  assert.doesNotMatch(body, /primary_trainer_id/);
  assert.doesNotMatch(body, /profiles\.email|profiles\.phone|\bemail\b|\bphone\b/i);
  assert.doesNotMatch(body, /api\.stripe|stripe\.com/i);
});

test("the switch leaves session counts, prices, and used-up endings alone", () => {
  assert.match(sql, /maxSessionsOverride/);
  assert.doesNotMatch(body, /status',\s*'ended'/);
  assert.doesNotMatch(body, /status',\s*'cancelled'/);
  assert.match(sql, /20261211120000_session_low_and_package_end/);
  assert.match(body, /primary_switch_errors/);
  assert.doesNotMatch(body, /package_end_schedules/);
});

function postgresAvailable() {
  const probe = spawnSync("sudo", ["-u", "postgres", "psql", "-d", "postgres", "-c", "select 1"], { encoding: "utf8" });
  return probe.status === 0;
}

function runSql(db, file) {
  spawnSync("sudo", ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "postgres", "-c", `drop database if exists ${db};`], { encoding: "utf8" });
  const created = spawnSync("sudo", ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "postgres", "-c", `create database ${db};`], { encoding: "utf8" });
  if (created.status !== 0) throw new Error(created.stderr || created.stdout);
  const run = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", db, "-f", file],
    { encoding: "utf8", cwd: new URL("../..", import.meta.url).pathname },
  );
  if (run.status !== 0) throw new Error(run.stderr || run.stdout || `${file} failed`);
  return `${run.stdout}\n${run.stderr}`;
}

test("local Postgres: each path and edge case", { skip: !postgresAvailable() }, () => {
  const out = runSql("primary_sessions_node", "supabase/tests/primary_follows_sessions_local.sql");
  assert.match(out, /all primary-session checks passed/);
  const checks = out.match(/NOTICE:  ok /g) || [];
  assert.ok(checks.length >= 30, `expected named checks, got ${checks.length}`);
});

test("local Postgres: live clients and bookings triggers, side effects, grants, rollback", { skip: !postgresAvailable() }, () => {
  const out = runSql("primary_faithful_node", "supabase/tests/primary_follows_sessions_faithful.sql");
  assert.match(out, /faithful primary-session checks passed/);
  assert.match(out, /a failed switch does not roll back the check-in/);
  assert.match(out, /a booked unused last session does not move primary/);
  assert.match(out, /slot move does not queue an EnrichFit cancel note/);
  assert.match(out, /anon cannot execute the switch/);
  assert.match(out, /rollback drops the switch/);
});
