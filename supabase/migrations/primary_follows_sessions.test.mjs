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
  assert.doesNotMatch(body, /stripe/i);
});

test("the switch leaves session counts, prices, and used-up endings alone", () => {
  assert.match(sql, /maxSessionsOverride/);
  assert.doesNotMatch(body, /status',\s*'ended'/);
  assert.doesNotMatch(body, /status',\s*'cancelled'/);
  assert.match(sql, /20261211120000_session_low_and_package_end/);
  assert.doesNotMatch(body, /create table/i);
});

function postgresAvailable() {
  const probe = spawnSync("sudo", ["-u", "postgres", "psql", "-d", "postgres", "-c", "select 1"], { encoding: "utf8" });
  return probe.status === 0;
}

test("local Postgres: primary moves to an entry that still has sessions", { skip: !postgresAvailable() }, () => {
  spawnSync("sudo", ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "postgres", "-c", "drop database if exists primary_sessions_node;"], { encoding: "utf8" });
  const created = spawnSync("sudo", ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "postgres", "-c", "create database primary_sessions_node;"], { encoding: "utf8" });
  if (created.status !== 0) throw new Error(created.stderr || created.stdout);
  const run = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "primary_sessions_node", "-f", "supabase/tests/primary_follows_sessions_local.sql"],
    { encoding: "utf8", cwd: new URL("../..", import.meta.url).pathname },
  );
  if (run.status !== 0) throw new Error(run.stderr || run.stdout || "local primary session test failed");
  assert.match(run.stdout + run.stderr, /all primary-session checks passed/);
});
