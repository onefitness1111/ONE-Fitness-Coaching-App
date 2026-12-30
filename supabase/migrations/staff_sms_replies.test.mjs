import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const sql = readFileSync(new URL("./20261230120000_staff_sms_replies.sql", import.meta.url), "utf8");
const code = sql.split("\n").filter((l) => !l.trim().startsWith("--")).join("\n");

test("shared staff phones resolve as staff, and a unique client still wins", () => {
  assert.match(code, /create or replace function public\.profile_id_for_sms/);
  assert.match(code, /p\.role in \('owner', 'coach'\)/);
  assert.match(code, /cardinality\(client_ids\) = 1/);
  assert.match(code, /return owner_ids\[1\]/);
});

test("staff_sms_forwards is service-role only and records the thread", () => {
  assert.match(code, /create table if not exists public\.staff_sms_forwards/);
  assert.match(code, /conversation_kind text not null check \(conversation_kind in \('coach', 'business'\)\)/);
  assert.match(code, /alter table public\.staff_sms_forwards enable row level security;/);
  assert.match(code, /revoke all on table public\.staff_sms_forwards from public, anon, authenticated;/);
  assert.match(code, /grant all on table public\.staff_sms_forwards to service_role;/);
  assert.equal(code.includes("primary_trainer_id"), false);
});
