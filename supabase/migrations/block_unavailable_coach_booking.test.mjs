import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const sql = readFileSync(new URL("./20261229223000_block_unavailable_coach_booking.sql", import.meta.url), "utf8");

function fnBody(name) {
  const start = sql.indexOf(`create or replace function public.${name}(`);
  assert.ok(start >= 0, `${name} is missing`);
  const next = sql.indexOf("create or replace function public.", start + 1);
  return sql.slice(start, next < 0 ? sql.length : next);
}

test("every booking insert and every schedule move is checked", () => {
  assert.ok(sql.includes("create trigger block_unavailable_coach_booking\n  before insert or update of trainer_id, date, slot_min, duration_min, cancelled_at\n  on public.bookings"));
  assert.ok(sql.includes("drop trigger if exists block_unavailable_coach_booking on public.bookings;"));
  assert.ok(sql.includes("Draft only. Do not apply"));
});

test("overlap uses gym dates and minutes, including all-day and a start with no end", () => {
  const body = fnBody("coach_unavailability_covers");
  assert.ok(body.includes("America/Los_Angeles") || sql.includes("America/Los_Angeles"));
  assert.ok(body.includes("allDay"));
  assert.ok(body.includes("24 * 60"));
  assert.ok(body.includes("start_min < slot + duration and end_min > slot"));
  assert.ok(body.includes("day_text < start_day or day_text > end_day"));
});

test("the owner cannot override unavailability, and cancelled rows are left alone", () => {
  const body = fnBody("block_unavailable_coach_booking");
  assert.ok(body.includes("new.cancelled_at is not null"));
  assert.ok(body.includes("This coach is unavailable at that time."));
  assert.ok(body.includes("coach_unavailable"));
  assert.equal(body.includes("is_owner"), false);
  assert.equal(body.includes("'owner'"), false);
  assert.equal(sql.includes("stripe"), false);
});
